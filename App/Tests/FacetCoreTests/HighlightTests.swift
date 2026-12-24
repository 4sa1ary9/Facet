import Foundation
import Testing
@testable import FacetCore

struct HighlightTests {
    @Test func highlightReviewQueueBudgetAndHistory() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let today = Calendar.current.startOfDay(for: .now)
            let start = try #require(Calendar.current.date(byAdding: .day, value: -2, to: today))
            let paper = "llm/wiki/模型 A.md"
            let ids = (0..<14).map { _ in UUID() }
            let events = ids.enumerated().map { i, id in
                HighlightEvent(type: .add, at: i == 13 ? today : start + Double(i), id: id,
                               path: i == 1 ? "sources/raw/原文.pdf" : i.isMultiple(of: 3) ? paper : "llm/wiki/其他.md",
                               paper: i == 1 ? paper : nil, page: i == 1 ? 2 : nil,
                               offset: 0, quote: "摘录\(i)", prefix: "", suffix: "")
            }
            try index.workspace.appendLog(events)
            func replay(_ offset: Double) throws -> Learning { try Learning(index, at: today + offset, minutes: 0, preview: false) }
            try replay(1).editHighlight(ids[12], paused: true, at: today + 2)
            let study = try replay(3)
            let queue = study.highlightQueue()
            #expect(queue.count == 10 && queue.prefix(3).map(\.id) == [ids[0], ids[2], ids[1]])
            #expect(!queue.contains { $0.id == ids[12] || $0.id == ids[13] })
            #expect(study.highlightQueue(Array(study.marks.values)).count == 13)
            #expect(study.overview().overdue == 12 && study.overview().due[0].highlights == 12)
            #expect(study.overview().due[1].count == 1)
            let early = try #require(study.marks[ids[13]])
            try study.rate(early, grade: .again, at: today + 4)
            let updated = try replay(5)
            #expect(!updated.containsReview(early))
            let mark = try #require(updated.marks[early.id])
            let due = updated.nextReview(mark, grade: .easy, at: today + 6).due
            try updated.rate(mark, grade: .easy, at: today + 6)
            #expect(try replay(7).highlightQueue().count == 9)
            for (i, item) in queue.prefix(9).enumerated() {
                try study.rate(item, grade: .good, at: today + Double(10 + i))
            }
            let done = try replay(20)
            #expect(done.highlightQueue().isEmpty && done.highlightQueue([queue[9]]).count == 1)
            #expect(done.marks[mark.id]?.due == due)
            #expect(done.completed(on: done.day) == [.highlights(10)] && done.recordedDays == [done.day])
            #expect(done.overview().days.last?.count == 1 && done.overview().due.first?.count == 3)
            #expect(done.spent == 0 && done.planned == 0 && done.history.isEmpty && done.today.isEmpty)
            try index.workspace.undoStudy(today + 18, at: today + 21)
            #expect(try replay(22).highlightQueue().count == 1)
        }
    }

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
        let middle = try Highlight.Anchor(source: limit + "中" + limit, range: NSRange(location: limit.utf16.count, length: 1),
                                          text: "中", heading: [])
        #expect(middle.prefix.count == 120 && middle.suffix.count == 120)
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
            try Learning(index, at: start).highlight(path, selection: a, ranges: [:],
                                                    style: .underline, color: .blue, at: start, capture: capture)
            let initial = try Learning(index, at: start)
            let first = try #require(initial.marks.values.first)
            #expect(first.style == .underline && first.color == .blue)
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
            #expect(mark.style == .underline && mark.color == .blue)
            #expect(mark.ratings.count == 1 && mark.ratings.first?.1 == .easy)
            #expect(mark.due == Learning.schedule(after: date + 2, grades: [(date + 2, .easy)]).due)
            #expect(merged.history.isEmpty && merged.topics.isEmpty && merged.spent == 0 && merged.planned == 5)
            let plan = try scoped.today(at: date + 5)
            #expect(plan.items.map(\.text) == ["[[llm/wiki/模型 A.md]]"] && plan.items.first?.done == false)
            try index.workspace.undoStudy(date + 4, at: date + 6)
            let undone = try Learning(index, at: date + 7)
            #expect(undone.marks[first.id]?.anchor == first.anchor)
            #expect(undone.marks[second]?.style == .highlight && undone.marks[second]?.color == .yellow)
            #expect(undone.marks[second]?.anchor.quote == " A")
            #expect(try Learning(index, at: date + 5).marks.count == 1)
            try undone.editHighlight(first.id, tag: "", paused: true, at: date + 8)
            let paused = try #require(Learning(index, at: date + 9).marks[first.id])
            #expect(paused.tag == nil && paused.paused && paused.due == mark.due)
            try undone.editHighlight(first.id, style: .highlight, color: .pink, at: date + 10)
            let updated = try #require(Learning(index, at: date + 11).marks[first.id])
            #expect(updated.style == .highlight && updated.color == .pink)
            try index.workspace.undoStudy(date + 10, at: date + 12)
            let restored = try #require(Learning(index, at: date + 13).marks[first.id])
            #expect(restored.style == .underline && restored.color == .blue && restored.paused)
        }
    }

    @Test func legacyAndUnknownHighlightAppearance() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let legacy = UUID(), future = UUID()
            let log = try index.workspace.logFile(at: Date(timeIntervalSince1970: 1))
            try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
            let json = """
            {"type":"mark.add","at":1000,"id":"\(legacy)","path":"llm/wiki/模型 A.md","offset":2,"quote":"模型","prefix":"# ","suffix":""}
            {"type":"mark.add","at":2000,"id":"\(future)","path":"llm/wiki/模型 A.md","offset":5,"quote":"A","prefix":"","suffix":"","style":"underline","color":"purple"}
            {"type":"mark.edit","at":3000,"id":"\(future)","style":"wave","color":"teal","paused":true}
            """
            try Data(json.utf8).write(to: log)
            let marks = try Learning(index).marks
            #expect(marks[legacy]?.style == .highlight && marks[legacy]?.color == .yellow)
            #expect(marks[future]?.style == .highlight && marks[future]?.color == .yellow && marks[future]?.paused == true)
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
