import Foundation
import Testing
@testable import FacetCore

private let model = "llm/wiki/模型 A.md"
private let frequency = "computer-vision/wiki/frequency/频域.md"
private let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12))!

struct ReadingPlanTests {
    @Test(arguments: [RecordAgent.claude, .codex])
    func selection(agent: RecordAgent) throws {
        try withWorkspace { root, db in
            let fm = FileManager.default
            let fake = root.appendingPathComponent("fake-agent")
            try fm.createSymbolicLink(atPath: root.appendingPathComponent("llm/wiki/链接.md").path, withDestinationPath: "模型 A.md")
            let index = try Index(workspace: root, databaseURL: db)
            var plan = try ReadingPlan(index)
            let wish = "复习频域"
            let day = localDay(start)
            let picks = try plan.suggest(using: ProcessingRun(), agent: agent, recent: [], wish: wish, day: day, executable: fake)
            let result = try plan.add(picks, day: day, wish: wish, at: start)
            #expect(result.count == 2)
            for skipped in ["缺少路径", "遗漏理由.md", "../outside.md", "链接.md", "缺失.md", "records/"] {
                #expect(result.message.contains(skipped))
            }
            #expect(plan.targets[frequency] == "cv-crack/wiki/frequency/频域.md")
            #expect(plan.latest[frequency]?.reason == "复习频域特征。")
            let calls = try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)
            #expect(agent == .codex ? calls.contains("--sandbox read-only") : !calls.contains("Write"))
            let extra = try plan.suggest(using: ProcessingRun(), agent: agent, recent: [], wish: "附加字段", day: day, executable: fake)
            #expect(extra.map(\.path) == [model])
            let scoped = try Index(workspace: root, scope: "cv-crack", databaseURL: db)
            #expect(try scoped.today(at: start).items.isEmpty)
            try plan.change(#require(plan.latest[frequency]), to: .today, at: start)
            #expect(try scoped.today(at: start).items.map(\.text) == ["[[cv-crack/wiki/frequency/频域.md]]"])
            #expect(throws: FacetError.self) {
                try plan.suggest(using: ProcessingRun(), agent: agent, recent: [], wish: "无效回复", day: day, executable: fake)
            }
            let cancelled = ProcessingRun()
            cancelled.cancel()
            #expect(throws: CancellationError.self) {
                try plan.suggest(using: cancelled, agent: agent, recent: [], wish: nil, day: day, executable: fake)
            }
        }
    }

    @Test func previewAndConfirmationUseTheSameRules() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            var plan = try ReadingPlan(index)
            let day = localDay(start)
            let picks: [ReadingPlan.Pick] = [
                .init(path: model, reason: "  "), .init(path: frequency, reason: "分\n行"),
                .init(path: frequency, reason: "  复习频域  "), .init(path: frequency, reason: "重复"),
                .init(path: model, reason: "对比模型"),
            ]
            let preview = plan.selection(picks, day: day).accepted
            #expect(preview.map(\.path) == [frequency, model])
            #expect(preview.first?.reason == "复习频域")
            try FileManager.default.removeItem(at: root.appendingPathComponent(model))
            let result = try plan.add(preview, day: day, wish: nil, at: start)
            #expect(result.count == 1 && result.message.contains(model))
            #expect(plan.latest[frequency]?.reason == preview.first?.reason)
            #expect(try index.today(at: start).items.isEmpty)
            try plan.change(#require(plan.latest[frequency]), to: .today, at: start)
            #expect(try index.today(at: start).items.count == 1)
            #expect(plan.selection(preview, day: day).accepted.isEmpty)
        }
    }

    @Test func replayAcrossDaysAndDevices() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            var plan = try ReadingPlan(index)
            _ = try plan.add([.init(path: model, reason: "模型"), .init(path: frequency, reason: "频域")],
                             day: localDay(start), wish: nil, at: start)
            let log = try index.workspace.file(".facet/log/2026-12")
            let source = try #require(FileManager.default.contentsOfDirectory(at: log, includingPropertiesForKeys: nil).first)
            try FileManager.default.moveItem(at: source, to: log.appendingPathComponent("other.jsonl"))
            try plan.change(#require(plan.latest[model]), to: .tomorrow, at: start + 1)
            #expect(plan.due(on: localDay(start)).map(\.path) == [frequency])
            let later = start + 2 * 86400
            plan = try ReadingPlan(index)
            #expect(plan.due(on: localDay(later)).map(\.day) == ["2026-12-31", "2027-01-01"])
            try plan.change(#require(plan.latest[frequency]), to: .dismiss, at: later)
            try plan.change(#require(plan.latest[model]), to: .today, at: later + 1)
            try plan.change(#require(plan.latest[model]), to: .revisit, at: later + 2)
            plan = try ReadingPlan(index)
            #expect(plan.due(on: "2027-01-04").isEmpty)
            let revisit = try #require(plan.due(on: "2027-01-09").first)
            #expect(("2027-01-05"..."2027-01-09").contains(revisit.day))
            #expect(plan.due(on: revisit.day).map(\.path) == [model])
            try plan.change(revisit, to: .done, at: later + 7 * 86400)
            #expect(try ReadingPlan(index).items.isEmpty)
            let snapshot = try index.workspace.file(".facet/plans/\(Workspace.logDevice)/\(revisit.day).md")
            #expect(try String(contentsOf: snapshot, encoding: .utf8).contains("- [x] [[\(model)]]"))
            #expect(try index.workspace.reviews().isEmpty)
        }
    }

    @Test func onlyNewSiblingsTriggerPair() throws {
        try withWorkspace { root, db in
            var index = try Index(workspace: root, databaseURL: db)
            let path = "artificial-intelligence/wiki/注意力.md"
            var plan = try ReadingPlan(index)
            _ = try plan.add([.init(path: path, reason: "回顾")], day: localDay(start), wish: nil, at: start)
            try plan.change(#require(plan.latest[path]), to: .similar, at: start + 1)
            try "其他".write(to: root.appendingPathComponent("llm/wiki/新增.md"), atomically: true, encoding: .utf8)
            try index.refresh()
            plan = try ReadingPlan(index)
            plan.matchNewNotes(at: start + 2)
            #expect(plan.items.isEmpty)
            let new = "artificial-intelligence/wiki/新注意力.md"
            try "注意力".write(to: root.appendingPathComponent(new), atomically: true, encoding: .utf8)
            try index.refresh()
            plan = try ReadingPlan(index)
            plan.matchNewNotes(at: start + 3)
            plan.matchNewNotes(at: start + 4)
            #expect(plan.items.map(\.path).sorted() == [path, new].sorted())
            #expect(try ReadingPlan(index).items.isEmpty)
            let preview = try Learning(index, at: start + 5)
            let old = try #require(preview.candidates.first { $0.article?.path == path })
            try preview.generate([old.id], at: start + 5)
            #expect(try index.today(at: start + 5).items.map(\.text) == ["[[\(path)]]"])
            #expect(try ReadingPlan(index).items.map(\.path).sorted() == [path, new].sorted())
        }
    }
}
