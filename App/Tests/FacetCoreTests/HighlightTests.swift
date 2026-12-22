import Foundation
import Testing
@testable import FacetCore

struct HighlightTests {
    @Test func locateHighlightsWithUnicodeAndAmbiguousQuotes() throws {
        let source = "中文👩‍💻\n第一句。重复。第二句。重复。"
        let range = (source as NSString).range(of: "重复", options: .backwards)
        let anchor = try Highlight.Anchor(source: source, range: range, text: "重复", heading: [])
        #expect(anchor.locate(in: source.replacingOccurrences(of: "\n", with: "\r\n")) == range)
        let moved = "🟢前言" + source
        #expect(anchor.locate(in: moved) == (moved as NSString).range(of: "重复", options: .backwards))
        #expect(anchor.locate(in: "甲重复乙，丙重复丁") == nil)
        #expect(anchor.locate(in: source.replacingOccurrences(of: "重复", with: "改写")) == nil)
        let emoji = (source as NSString).range(of: "👩‍💻")
        let icon = try Highlight.Anchor(source: source, range: emoji, text: "👩‍💻", heading: [])
        #expect(icon.locate(in: "👩‍💻") == NSRange(location: 0, length: emoji.length))
        let limit = String(repeating: "👩‍💻", count: 2000)
        let full = NSRange(location: 0, length: limit.utf16.count)
        let long = try Highlight.Anchor(source: limit, range: full, text: limit, heading: [])
        #expect(long.locate(in: limit) == full)
        #expect(throws: FacetError.self) {
            try Highlight.Anchor(source: limit + "字", range: NSRange(location: 0, length: full.length + 1),
                                 text: limit + "字", heading: [])
        }
    }

    @Test func highlightMergeReplaysGradesAndUndoesAsOneOperation() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let scoped = try Index(workspace: root, scope: "llm", databaseURL: db)
            let date = Calendar.current.startOfDay(for: .now)
            let start = try #require(Calendar.current.date(byAdding: .day, value: -1, to: date))
            let path = "llm/wiki/模型 A.md"
            let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            func capture(_ span: NSRange) throws -> Highlight.Anchor {
                try .init(source: source, range: span, text: (source as NSString).substring(with: span), heading: [])
            }
            let a = NSRange(location: 2, length: 2), b = NSRange(location: 4, length: 2)
            try Learning(index, at: start).highlight(path, selection: a, ranges: [:], at: start, capture: capture)
            let initial = try Learning(index, at: start)
            let first = try #require(initial.marks.values.first)
            #expect(first.due == localDay(date))
            try initial.highlight(path, selection: b, ranges: [first.id: a], at: start + 1, capture: capture)
            let second = try #require(Learning(index, at: start + 2).marks.keys.first { $0 != first.id })
            try initial.editHighlight(first.id, tag: "backend", at: start + 3)
            try index.workspace.appendLog([
                PointEvent(type: .today, at: date, id: "llm:wiki/模型 A.md", minutes: 5),
                HighlightEvent(type: .review, at: date + 1, id: first.id, rating: .again),
                HighlightEvent(type: .review, at: date + 2, id: first.id, rating: .easy)
            ])
            let study = try Learning(index, at: date + 3, preview: false)
            try study.highlight(path, selection: NSRange(location: 3, length: 2),
                                ranges: [first.id: a, second: b], at: date + 4, capture: capture)
            let merged = try Learning(index, at: date + 5, preview: false)
            let mark = try #require(merged.marks[first.id])
            #expect(merged.marks.count == 1 && mark.tag == "backend")
            #expect(mark.anchor.quote == "模型 A")
            #expect(mark.ratings.count == 1 && mark.ratings.first?.1 == .easy)
            #expect(mark.due == Learning.schedule(after: date + 2, grades: [(date + 2, .easy)]).due)
            #expect(merged.history.isEmpty && merged.topics.isEmpty && merged.spent == 0 && merged.planned == 5)
            let plan = try scoped.today(at: date + 5)
            #expect(plan.items.map(\.text) == ["[[llm/wiki/模型 A.md]]"] && plan.items.first?.done == false)
            try index.workspace.undoStudy(date + 4, at: date + 6)
            let undone = try Learning(index, at: date + 7)
            #expect(undone.marks[first.id]?.anchor == first.anchor)
            #expect(undone.marks[second]?.anchor.quote == " A")
            #expect(try Learning(index, at: date + 5).marks.count == 1)
            try undone.editHighlight(first.id, tag: "", paused: true, at: date + 8)
            let paused = try #require(Learning(index, at: date + 9).marks[first.id])
            #expect(paused.tag == nil && paused.paused && paused.due == mark.due)
        }
    }

    @Test func highlightsFollowNoteAndStandalonePDFMoves() throws {
        try withWorkspace { root, db in
            let file = "llm/wiki/模型 A.md", pdf = "llm/wiki/论文.pdf"
            let moved = "llm/wiki/改名.md", attachment = "llm/wiki/改名.pdf"
            try Data().write(to: root.appendingPathComponent(pdf))
            var index = try Index(workspace: root, databaseURL: db)
            let noteID = UUID(), pdfID = UUID(), at = Date.now - 10
            try index.workspace.appendLog([
                HighlightEvent(type: .add, at: at, id: noteID, path: file, offset: 2, quote: "模型", prefix: "# ", suffix: " A"),
                HighlightEvent(type: .add, at: at, id: pdfID, path: pdf, paper: file, page: 3, offset: 0, quote: "一", prefix: "", suffix: "")
            ])
            _ = try index.move([(pdf, attachment)], apply: true)
            try index.refresh()
            _ = try index.move([(file, moved)], apply: true)
            try index.refresh()
            let study = try Learning(index)
            #expect(study.marks[noteID]?.path == moved)
            #expect(study.marks[pdfID]?.path == attachment)
            #expect(study.marks[pdfID]?.paper == moved && study.marks[pdfID]?.page == 3)
        }
    }
}
