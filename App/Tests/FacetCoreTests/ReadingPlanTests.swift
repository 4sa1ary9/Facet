import Foundation
import Testing
@testable import FacetCore

private let model = "llm/wiki/模型 A.md"
private let frequency = "computer-vision/wiki/frequency/频域.md"
private let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12))!

struct ReadingPlanTests {
    @Test func paperAbbreviationsKeepTheOriginalLinkAndTitle() throws {
        try withWorkspace { root, db in
            let title = "GLCP: Global-to-Local Connectivity Preservation for Tubular Structure Segmentation"
            let file = "computer-vision/notes/thin/note.md"
            try Data("# \(title)".utf8).write(to: root.appendingPathComponent(file))
            let index = try Index(workspace: root, databaseURL: db)
            let paper = try #require(index.papers.first { $0.path == "cv-crack/notes/thin/note.md" })
            #expect(paper.title == title && paper.shortTitle == "GLCP")
            #expect(try ReadingPlan(index).targets[file] == paper.path)
            #expect(Paper.abbreviation("Frequency-aware network (FACS-net) and topology loss (CT-loss)", aliases: []) == "FACS-net")
            #expect(Paper.abbreviation("Attention Residuals (AttnRes)", aliases: []) == "AttnRes")
            #expect(Paper.abbreviation("A long descriptive paper name without an acronym", aliases: ["简称"]) == "简称")
            #expect(Paper.abbreviation("CrackSSM", aliases: []) == "CrackSSM")
        }
    }

    @Test func configuredResearchAreaUsesLibraryIDAndPhysicalPicks() throws {
        try withWorkspace { root, db in
            let manifest = "facet: 1\nid: text\nstudy_area: research\n"
            try Data(manifest.utf8).write(to: root.appendingPathComponent("llm/facet.yaml"))
            let index = try Index(workspace: root, databaseURL: db)
            let plan = try ReadingPlan(index)
            let picks = plan.selection([.init(path: model, reason: "研究方向")], day: localDay(start))
            #expect(picks.accepted.map(\.area) == [.research])
            #expect(plan.area(of: "text/wiki/模型 A.md") == .research)
        }
    }

    @Test func directPaperReadingUpdatesHistoryWithoutCreatingATask() throws {
        try withWorkspace { root, db in
            let folder = "computer-vision/notes/thin/"
            let main = folder + "note.md"
            for name in ["paper.md", "understanding.md"] {
                try Data(name.utf8).write(to: root.appendingPathComponent(folder + name))
            }
            let index = try Index(workspace: root, databaseURL: db)
            var plan = try ReadingPlan(index)
            let picks = ["paper.md", "understanding.md", "note.md"].map {
                ReadingPlan.Pick(path: folder + $0, reason: "同一篇论文")
            }
            #expect(plan.selection(picks, day: localDay(start)).accepted.map(\.path) == [main])
            let original = try #require(plan.targets[folder + "paper.md"])
            let personal = try #require(plan.targets[folder + "understanding.md"])
            #expect(original != personal)
            try plan.readNext(personal, at: start)
            let study = try Learning(index, at: start, preview: false)
            let finish = try study.material(original, in: index, finish: true)
            try study.confirm(finish, chosen: [], at: start + 1)
            let updated = try Learning(index, at: start + 2, preview: false)
            try updated.confirm(updated.material(personal, in: index, finish: true), chosen: [], at: start + 2)
            let events = try WorkspaceLog(index.workspace, for: .reading).reading
            #expect(events.filter { $0.action == .done }.map(\.path) == [main])
            #expect(updated.plan.latest[main]?.action == .next)
            #expect(updated.readingHistory == [updated.day: [main]])
            #expect(updated.spent == 0 && updated.planned == 0)
            #expect(try index.today(at: start + 2).items.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".facet/plans").path))
            _ = try updated.plan.suggest(using: ProcessingRun(), agent: .claude, recent: [personal], wish: nil,
                                         day: updated.day, preview: updated, executable: root.appendingPathComponent("fake-agent"))
            let input = try String(contentsOf: root.appendingPathComponent("selection-input"), encoding: .utf8)
            #expect(input.contains("课题论文已标记读完：[\"\(main)\"]"))
        }
    }

    @Test func assignedPaperKeepsOneCompletionAfterRevisiting() throws {
        try withWorkspace { root, db in
            let main = "computer-vision/notes/thin/note.md"
            let original = "computer-vision/notes/thin/paper.md"
            try Data("原文".utf8).write(to: root.appendingPathComponent(original))
            let index = try Index(workspace: root, databaseURL: db)
            var plan = try ReadingPlan(index)
            let path = try #require(plan.targets[original])
            try plan.offer(path, at: start)
            #expect(throws: FacetError.self) { try plan.offer("cv-crack/notes/thin/note.md", at: start) }
            let box = try Learning(index, at: start, preview: false)
            let article = try #require(box.candidates.first { $0.article?.path == main })
            try box.generate([article.id], at: start + 1)
            let study = try Learning(index, at: start + 1, preview: false)
            try study.confirm(study.material(path, in: index, finish: true), chosen: [], at: start + 2)
            plan = try ReadingPlan(index)
            #expect(plan.selection([.init(path: original, reason: "重复")], day: study.day).accepted.isEmpty)
            try plan.readNext(path, at: start + 3)
            try index.workspace.appendLog([PlannedReading(at: start + 4, path: original, day: study.day, reason: "另一端读完",
                                                         action: .done, minutes: 5)])
            let replayed = try Learning(index, at: start + 5, preview: false)
            #expect(replayed.spent == article.minutes && replayed.planned == 0)
            #expect(replayed.plan.completed.count == 1 && replayed.plan.latest[main]?.action == .next)
            #expect(replayed.readingHistory == [study.day: [main]])
            #expect(try index.today(at: start + 5).items.map(\.done) == [true])
            let file = try index.workspace.file(".facet/plans/\(Workspace.logDevice)/\(study.day).md")
            #expect(try String(contentsOf: file, encoding: .utf8).contains("- [x] [[\(main)]]"))
        }
    }

    @Test func newRecommendationsOnlyReplaceAutomaticItems() throws {
        try withWorkspace { root, db in
            let manual = "llm/notes/资料.md"
            let carried = "llm/notes/未完成.md"
            let automatic = "computer-vision/notes/thin/note.md"
            let wished = "llm/notes/愿望.md"
            for path in [carried, wished] { try Data(path.utf8).write(to: root.appendingPathComponent(path)) }
            let index = try Index(workspace: root, databaseURL: db)
            var plan = try ReadingPlan(index)
            try plan.offer(manual, at: start)
            try plan.save([.init(at: start - 86400, path: carried, day: localDay(start - 86400), reason: "昨日读物",
                                 action: .today, minutes: 8)])
            let day = localDay(start)
            _ = try plan.add([.init(path: wished, reason: "愿望选读")], day: day, wish: "想读", at: start)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 120)
            plan = preview.plan
            let first = try [carried, manual, model].map { file -> ReadingPlan.Pick in
                let candidate = try #require(preview.candidates.first { $0.path == file })
                return .init(path: file, reason: "重读", candidateID: candidate.id)
            } + [ReadingPlan.Pick(path: automatic, reason: "论文")]
            let result = try plan.add(first, day: day, wish: nil, at: start + 1, preview: preview)
            #expect(result.count == 4)
            let mixed = try Learning(index, at: start + 1, minutes: 120, preview: false)
            let order = mixed.candidates.filter(\.recommended).map(\.path)
            #expect(order == [carried, manual, model, "cv-crack/notes/thin/note.md", wished])
            let after = try Learning.recommendationPreview(index, at: start + 2, minutes: 120)
            #expect(after.plan.latest[carried]?.day == localDay(start - 86400))
            #expect(after.planned == 0 && after.points["llm:wiki/模型 A.md"]?.suggestion?.rank == 2)
            #expect(try index.today(at: start + 2).items.isEmpty)
            _ = try plan.add([.init(path: "无效.md", reason: "失效")], day: day, wish: nil, at: start + 2, preview: after)
            #expect(plan.items.contains { $0.path == automatic })
            _ = try plan.add([.init(path: frequency, reason: "新推荐")], day: day, wish: nil, at: start + 3, preview: after)
            let current = try Learning(index, at: start + 4, preview: false)
            #expect(current.points["llm:wiki/模型 A.md"]?.suggestion == nil)
            #expect(Set(current.plan.items.map(\.path)) == [manual, carried, frequency, wished])
            #expect(current.plan.latest[manual]?.reason == "手动选读")
            #expect(current.plan.latest[carried]?.reason == "昨日读物")
            #expect(current.plan.latest[wished]?.wish == "想读")
            try plan.ignore(#require(current.plan.latest[frequency]), at: start + 4)
            #expect(plan.selection([.init(path: frequency, reason: "再推荐")], day: day).accepted.isEmpty)
            let again = try Learning.recommendationPreview(index, at: start + 5, minutes: 120)
            let id = try #require(again.points.values.first { $0.path == again.plan.targets[frequency] }).id
            let byID = ReadingPlan.Pick(path: frequency, reason: "换成知识点", candidateID: id)
            #expect(again.plan.selection([byID], day: day, preview: again).accepted.isEmpty)
            let tomorrow = try Learning.recommendationPreview(index, at: start + 86400, minutes: 120)
            #expect(tomorrow.plan.selection([byID], day: tomorrow.day, preview: tomorrow).accepted.count == 1)
        }
    }

    @Test func independentLimitsAndNextReading() throws {
        try withWorkspace { root, db in
            var picks = [ReadingPlan.Pick]()
            for i in 1...6 {
                let path = "llm/notes/补充\(i).md"
                try Data("# 补充\(i)".utf8).write(to: root.appendingPathComponent(path))
                picks.append(.init(path: path, reason: "对比"))
            }
            let index = try Index(workspace: root, databaseURL: db)
            let day = localDay(start)
            let limited = try Learning.recommendationPreview(index, at: start, minutes: 5)
            #expect(Set(limited.candidates.map { limited.plan.area(of: $0.path) }) == [.personal, .research])
            var plan = limited.plan
            picks.append(.init(path: frequency, reason: "课题"))
            let selected = plan.selection(picks, day: day)
            #expect(selected.accepted.map(\.path) == picks.prefix(5).map(\.path) + [frequency])
            #expect(selected.skipped == [picks[5].path])

            let next = "llm/notes/资料.md"
            try plan.readNext(next, at: start - 86400)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 120)
            let candidate = try #require(preview.candidates.first { $0.article?.path == next })
            plan = preview.plan
            let pick = ReadingPlan.Pick(path: next, reason: "下次一起读", candidateID: candidate.id)
            _ = try plan.add([pick], day: day, wish: nil, at: start, preview: preview)
            let box = try Learning(index, at: start, preview: false)
            #expect(box.plan.latest[next]?.action == .next)
            #expect(!box.candidates.contains { $0.article?.path == next })
            #expect(try index.today(at: start).items.isEmpty)
        }
    }

    @Test func checkedArticlesAndPointsSurviveRefreshingUntilGeneration() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 120)
            var plan = preview.plan
            let card = try #require(preview.candidates.first { $0.path == model })
            let paper = "computer-vision/notes/thin/note.md"
            let first = [ReadingPlan.Pick(path: model, reason: "新知识", candidateID: card.id),
                         .init(path: paper, reason: "课题论文"), .init(path: "llm/notes/资料.md", reason: "可替换")]
            _ = try plan.add(first, day: preview.day, wish: nil, at: start, preview: preview)
            let current = try Learning.recommendationPreview(index, at: start + 1, minutes: 120)
            let article = try #require(current.candidates.first { $0.article?.path == paper })
            let checked: Set<String> = [card.id, article.id]
            plan = current.plan
            _ = try plan.add([.init(path: frequency, reason: "下一批")], day: current.day, wish: nil,
                             at: start + 1, preview: current, keeping: checked)
            let box = try Learning(index, at: start + 2, preview: false)
            #expect(box.candidates.map(\.suggestion) == ["下一批", "新知识", "课题论文"])
            #expect(try index.today(at: start + 2).items.isEmpty)
            try box.generate(checked, at: start + 2)
            let scheduled = try Learning(index, at: start + 3, preview: false)
            #expect(scheduled.selected.map(\.id) == [card.id] && scheduled.reading.map(\.path) == [paper])
            #expect(scheduled.candidates.map(\.suggestion) == ["下一批"])
        }
    }

    @Test func shortSessionsUseTheAvailableBudgetWithoutDroppingPicks() throws {
        try withWorkspace { root, db in
            let picks = try (1...5).map { i -> ReadingPlan.Pick in
                let file = "llm/notes/论文\(i).md"
                try Data("# 论文 \(i)".utf8).write(to: root.appendingPathComponent(file))
                return .init(path: file, reason: "按优先级阅读")
            }
            let index = try Index(workspace: root, databaseURL: db)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 37)
            var plan = preview.plan
            _ = try plan.add(picks, day: preview.day, wish: nil, at: start, preview: preview)
            let five = try Learning(index, at: start, minutes: 37, preview: false)
            #expect(five.candidates.filter(\.recommended).map(\.minutes) == [8, 8, 8, 8, 5])
            try five.ignore(#require(five.candidates.first).id, at: start + 1)
            let four = try Learning(index, at: start + 1, minutes: 37, preview: false)
            #expect(four.candidates.filter(\.recommended).map(\.minutes) == [8, 8, 8, 8])
            #expect(four.plan.selection(picks, day: four.day, preview: four).skipped == [picks[0].path])
            try four.generate(Set(four.candidates.map(\.id)), at: start + 2)
            #expect(try Learning(index, at: start + 2, preview: false).planned == 32)
        }
    }

    @Test func agentPicksStaySeparateUntilGeneration() throws {
        try withWorkspace { root, db in
            let old = "computer-vision/notes/old/note.md"
            let paper = "computer-vision/notes/thin/note.md"
            let article = "llm/notes/资料.md"
            let file = root.appendingPathComponent(old)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# 旧论文".utf8).write(to: file)
            let index = try Index(workspace: root, databaseURL: db)
            let yesterday = start - 86400
            let initial = try Learning(index, at: yesterday, preview: false)
            #expect(initial.candidates.isEmpty)
            try initial.learn(["agent:wiki/工具.md"], at: yesterday)
            var plan = initial.plan
            try plan.readNext(article, at: yesterday)
            try plan.save([.init(at: yesterday, path: old, day: localDay(yesterday), reason: "已读", action: .done)])
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 120)
            plan = preview.plan
            let picks = try plan.suggest(using: ProcessingRun(), agent: .claude, recent: [], wish: nil,
                                         day: preview.day, preview: preview, executable: root.appendingPathComponent("fake-agent"))
            let calls = try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)
            #expect(calls.contains("个人积累") && calls.contains("课题") && calls.contains("toread.md"))
            let input = try String(contentsOf: root.appendingPathComponent("selection-input"), encoding: .utf8)
            #expect(input.contains("复习") && input.contains("下次读") && input.contains("模型 A"))
            #expect(input.contains("课题论文已标记读完：[\"\(old)\"]"))
            #expect(input.contains(" \(paper)") && !input.contains(" \(old)"))
            let accepted = plan.selection(picks, day: preview.day, preview: preview).accepted
            #expect(accepted.map(\.area) == [.personal, .research])
            #expect(try Learning(index, at: start, preview: false).candidates.map(\.id) == ["agent:wiki/工具.md"])
            _ = try plan.add(accepted, day: preview.day, wish: nil, at: start, preview: preview)
            let later = start + 3 * 86400
            let box = try Learning(index, at: later, preview: false)
            #expect(box.planned == 0 && box.spent == 0)
            #expect(try index.today(at: later).items.isEmpty)
            #expect(box.candidates.filter(\.recommended).map { box.plan.area(of: $0.path) } == [.personal, .research])
            #expect(box.candidates.contains { $0.article?.path == article && !$0.recommended })
            let id = "llm:wiki/模型 A.md"
            try box.generate([id], at: later)
            let today = try Learning(index, at: later, preview: false)
            #expect(today.selected.map(\.id) == [id] && today.reading.isEmpty)
            #expect(today.candidates.contains { $0.article?.path == paper })
            #expect(try index.today(at: later).items.count == 1)
            let duplicate = [ReadingPlan.Pick(path: model, reason: "再次推荐")]
            #expect(today.plan.selection(duplicate, day: today.day, preview: today).accepted.isEmpty)
            try today.learn([id], at: later + 1)
            let finished = try Learning.recommendationPreview(index, at: later + 2, minutes: 120)
            #expect(finished.plan.selection(duplicate, day: finished.day, preview: finished).accepted.isEmpty)
        }
    }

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
