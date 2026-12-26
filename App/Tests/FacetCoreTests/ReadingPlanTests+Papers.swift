import FacetFixtures
import Foundation
import Testing
@testable import FacetCore

extension ReadingPlanTests {
    @Test func aReferenceDoesNotCreateATaskAndARequiredPaperWaitsItsTurn() throws {
        try withWorkspace { root, db in
            let a = "computer-vision/notes/thin/note.md"
            let b = "computer-vision/notes/another/note.md"
            try FileManager.default.createDirectory(at: root.appendingPathComponent("computer-vision/notes/another"),
                                                    withIntermediateDirectories: true)
            try Data("# 论文甲\n[[notes/another/note]]".utf8).write(to: root.appendingPathComponent(a))
            try Data("# 论文乙".utf8).write(to: root.appendingPathComponent(b))
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ t: Date) throws -> Learning { try Learning(index, at: t, minutes: 90, preview: false) }
            var plan = try ReadingPlan(index)
            try plan.offer(try #require(plan.targets[a]), at: start)
            let paper = try #require(study(start).candidates.first)
            try study(start).generate([paper.id], at: start)
            let today = try study(start + 1)
            #expect(today.candidates.isEmpty && today.relatedTasks.isEmpty)
            let required = Learning.Pick(path: b, reason: "需要看原始定义", relatedTo: paper.id)
            #expect(today.selection([.init(path: b, reason: "普通引用")], day: today.day).accepted.isEmpty)
            _ = try today.add([required], day: today.day, wish: nil, at: start + 2)
            let later = try study(start + 3)
            let pending = try #require(later.candidates.first)
            #expect(pending.article?.path == b && !pending.recommended)
            #expect(later.relatedTasks[pending.id]?.first?.id == paper.id)
            #expect(throws: FacetError.self) { try later.generate([pending.id], at: start + 3) }
            let delayed = try later.changeReading(#require(later.reading.first), to: .unread, at: start + 4)
            #expect(delayed.action == .unread)
            let skipped = try study(start + 5)
            #expect(skipped.spent == 0 && skipped.readingHistory.isEmpty)
            #expect(skipped.relatedTasks[pending.id]?.first?.status == "后续阅读")
            let next = try study(start + 86400)
            #expect(next.candidates.first?.id == paper.id && next.candidates.first?.unfinished == true)
            #expect(!next.plan.inProgress(paper.path) && next.candidates.filter(\.recommended).map(\.id) == [paper.id])
        }
    }

    @Test(arguments: [false, true])
    func researchSessionsCarryWithoutCompletingOrBookingTwoPapers(fromReadingPlan: Bool) throws {
        try withWorkspace { root, db in
            let a = "computer-vision/notes/thin/note.md"
            let b = "computer-vision/notes/another/note.md"
            let original = "computer-vision/notes/thin/paper.md"
            try FileManager.default.createDirectory(at: root.appendingPathComponent("computer-vision/notes/another"),
                                                    withIntermediateDirectories: true)
            try Data("# 另一篇\n[[notes/thin/note]]".utf8).write(to: root.appendingPathComponent(b))
            try Data("# 原文".utf8).write(to: root.appendingPathComponent(original))
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ at: Date) throws -> Learning { try Learning(index, at: at, minutes: 60, preview: false) }
            var plan = try ReadingPlan(index)
            let path = try #require(plan.targets[a])
            try plan.offer(try #require(plan.targets[original]), at: start)
            try plan.offer(try #require(plan.targets[b]), at: start + 1)
            let box = try study(start + 2)
            let first = try #require(box.candidates.first { $0.article?.path == a })
            let second = try #require(box.candidates.first { $0.article?.path == b })
            #expect(box.relatedTasks.isEmpty && box.choices(for: second.id).map(\.id) == [first.id])
            #expect(box.candidates.filter(\.recommended).map(\.id) == [first.id])
            #expect(first.minutes == 25 && second.minutes == 25)
            #expect(throws: FacetError.self) { try box.generate([first.id, second.id], at: start + 2) }
            #expect(try index.today(at: start + 2).items.isEmpty)
            try box.setMinutes(30, for: first, at: start + 3)
            try study(start + 4).generate([first.id], at: start + 4)
            let today = try study(start + 5)
            #expect(today.planned == 30 && today.spent == 0)
            #expect(throws: FacetError.self) { try today.generate([second.id], at: start + 5) }
            try today.changeReading(#require(today.reading.first), to: .progress, minutes: 18, at: start + 6)
            let paused = try study(start + 7)
            #expect(paused.history.isEmpty && paused.plan.completed.isEmpty)
            #expect(paused.spent == 18 && paused.planned == 0 && paused.plan.inProgress(path))
            #expect(paused.candidates.map(\.id) == [second.id] && !paused.candidates[0].recommended)
            #expect(throws: FacetError.self) { try paused.generate([second.id], at: start + 7) }
            #expect(try index.today(at: start + 7).items.isEmpty)
            let next = start + 86400
            let continued = try study(next)
            #expect(continued.spent == 0 && continued.plan.inProgress(path))
            #expect(continued.plan.lastSession(path) == 18)
            #expect(continued.candidates.first?.id == first.id && continued.candidates.first?.minutes == 25)
            let resume = Learning.Pick(path: a, reason: "继续推导", candidateID: first.id)
            let change = Learning.Pick(path: b, reason: "换一篇", candidateID: second.id)
            _ = try continued.add([resume], day: continued.day, wish: nil, at: next)
            let suggested = try study(next + 0.1)
            #expect(suggested.plan.paper(on: suggested.day) == nil && suggested.spent == 0)
            #expect(suggested.mainCandidates.map(\.id) == [first.id])
            _ = try suggested.add([change], day: continued.day, wish: nil, at: next + 0.2)
            let replaced = try study(next + 0.3)
            #expect(replaced.mainCandidates.map(\.id) == [first.id, second.id])
            #expect(replaced.plan.latest[a]?.action == .progress && replaced.plan.latest[a]?.day == continued.day)
            #expect(replaced.spent == 0 && replaced.plan.lastSession(path) == 18)
            if fromReadingPlan {
                try replaced.changeReading(#require(replaced.plan.latest[a]), to: .today, at: next + 0.4)
            } else {
                try replaced.generate([first.id], at: next + 0.4)
            }
            let active = try study(next + 1)
            #expect(active.planned == 25)
            try active.changeReading(#require(active.reading.first), to: .progress, minutes: 0, at: next + 2)
            let skipped = try study(next + 3)
            #expect(skipped.spent == 0 && skipped.plan.inProgress(path) && skipped.plan.completed.isEmpty)
            #expect(skipped.candidates.first?.id == second.id && skipped.candidates.first?.recommended == true)
            let finish = next + 3 * 86400
            try study(finish).generate([first.id], at: finish)
            let last = try study(finish + 1)
            try last.confirm(last.material(path, finish: true), chosen: [], at: finish + 1)
            let done = try study(finish + 2)
            #expect(!done.plan.inProgress(path) && done.spent == 25 && done.plan.completed.count == 1)
            #expect(done.plan.progress(on: localDay(start), file: a) == 18)
            #expect(throws: FacetError.self) { try done.generate([second.id], at: finish + 2) }
        }
    }

    @Test func oldDoubleBookingKeepsOnePaperAndDoesNotRewriteTheLog() throws {
        try withWorkspace { root, db in
            let a = "computer-vision/notes/thin/note.md"
            let b = "computer-vision/notes/another/note.md"
            try FileManager.default.createDirectory(at: root.appendingPathComponent("computer-vision/notes/another"),
                                                    withIntermediateDirectories: true)
            try Data("# 另一篇".utf8).write(to: root.appendingPathComponent(b))
            let index = try Index(workspace: root, databaseURL: db)
            let events = [a, b].map { PlannedReading(at: start, path: $0, day: localDay(start), reason: "阅读", action: .today, minutes: 12) }
            try index.workspace.appendLog(events)
            let study = try Learning(index, at: start, preview: false)
            #expect(study.reading.map(\.path) == [a] && study.planned == 12)
            #expect(study.candidates.map { $0.article?.path } == [b] && !study.candidates[0].recommended)
            #expect(try index.today(at: start).items.map(\.text) == ["[[cv-crack/notes/thin/note.md]]"])
            #expect(try WorkspaceLog(index.workspace, for: .reading).reading.map(\.action) == [.today, .today])
        }
    }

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
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 45)
            let picks = preview.selection([.init(path: model, reason: "研究方向")], day: localDay(start))
            #expect(picks.accepted.map(\.area) == [.research])
            #expect(preview.plan.area(of: "text/wiki/模型 A.md") == .research)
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
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 45)
            var plan = preview.plan
            let picks = ["paper.md", "understanding.md", "note.md"].map {
                Learning.Pick(path: folder + $0, reason: "同一篇论文")
            }
            #expect(preview.selection(picks, day: localDay(start)).accepted.map(\.path) == [main])
            let original = try #require(plan.targets[folder + "paper.md"])
            let personal = try #require(plan.targets[folder + "understanding.md"])
            #expect(original != personal)
            try plan.readNext(personal, at: start)
            let study = try Learning(index, at: start, preview: false)
            let finish = try study.material(original, finish: true)
            try study.confirm(finish, chosen: [], at: start + 1)
            let updated = try Learning(index, at: start + 2, preview: false)
            #expect(updated.documentStatus(personal) == .read && updated.nextDocument(after: original) == nil)
            try updated.confirm(updated.material(personal, finish: true), chosen: [], at: start + 2)
            let events = try WorkspaceLog(index.workspace, for: .reading).reading
            #expect(events.filter { $0.action == .done }.map(\.path) == [main])
            #expect(updated.plan.latest[main]?.action == .next)
            #expect(updated.readingHistory == [updated.day: [main]])
            #expect(updated.spent == 0 && updated.planned == 0)
            #expect(try index.today(at: start + 2).items.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".facet/plans").path))
            _ = try updated.suggest(using: ProcessingRun(), selection: .init(.claude), recent: [personal], wish: nil,
                                    day: updated.day, executable: Fixtures.agent)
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
            #expect(throws: FacetError.self) { try study.offerReading(path, next: true, at: start + 2) }
            try study.confirm(study.material(path, finish: true), chosen: [], at: start + 2)
            let preview = try Learning.recommendationPreview(index, at: start + 2, minutes: 45)
            plan = preview.plan
            #expect(preview.selection([.init(path: original, reason: "重复")], day: study.day).accepted.isEmpty)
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

    @Test func independentLimitsAndNextReading() throws {
        try withWorkspace { root, db in
            var picks = [Learning.Pick]()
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
            let selected = limited.selection(picks, day: day)
            #expect(selected.accepted.map(\.path) == picks.prefix(5).map(\.path) + [frequency])
            #expect(selected.skipped == [picks[5].path])

            let next = "llm/notes/资料.md"
            try plan.readNext(next, at: start - 86400)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 120)
            let candidate = try #require(preview.candidates.first { $0.article?.path == next })
            let pick = Learning.Pick(path: next, reason: "下次一起读", candidateID: candidate.id)
            _ = try preview.add([pick], day: day, wish: nil, at: start)
            let box = try Learning(index, at: start, preview: false)
            #expect(box.plan.latest[next]?.action == .next)
            #expect(!box.candidates.contains { $0.article?.path == next })
            #expect(try index.today(at: start).items.isEmpty)
        }
    }
}
