import Foundation
import Testing
@testable import FacetCore

extension LearningTests {
    @Test func onlyExplicitChoicesBecomeTasks() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let first = try Learning(index, at: start)
            let later = start + 9 * 86400
            let preview = try Learning(index, at: later)
            #expect(preview.candidates.map(\.id) == first.candidates.map(\.id))
            #expect(preview.selected.isEmpty && preview.reading.isEmpty && preview.planned == 0)
            #expect(try index.today(at: later).items.isEmpty)
            let selected = try #require(preview.candidates.first)
            try #require(preview.candidates.count > 1)
            #expect(throws: FacetError.self) { try first.generate([selected.id], at: later) }
            #expect(throws: FacetError.self) { try preview.generate([selected.id, "unknown"], at: later) }
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".facet/log").path))

            try preview.generate([selected.id], at: later)
            let today = try Learning(index, at: later, minutes: 5)
            #expect(today.selected.map(\.id) == [selected.id])
            #expect(today.planned == selected.minutes && today.spent == 0 && today.history.isEmpty)
            #expect(!today.candidates.contains { $0.id == selected.id })
            #expect(try index.today(at: later).items.map(\.done) == [false])
            #expect(throws: FacetError.self) { try today.generate([selected.id], at: later) }
            let next = later + 3 * 86400
            let skipped = try Learning(index, at: next)
            #expect(skipped.selected.isEmpty && skipped.history.isEmpty)
            #expect(skipped.candidates.first?.id == selected.id)
            #expect(skipped.candidates.filter { $0.id == selected.id }.count == 1)
            #expect(try index.today(at: next).items.isEmpty)
            try skipped.generate([selected.id], at: next)
            let again = try Learning(index, at: next)
            let scheduled = try #require(again.today.first { $0.id == selected.id })
            try again.returnToCandidates(scheduled, at: next + 1)
            #expect(throws: FacetError.self) { try Learning(index, at: next + 1).returnToCandidates(scheduled, at: next + 1) }
            #expect(try index.today(at: next + 1).items.isEmpty)
            try Learning(index, at: next + 1).generate([selected.id], at: next + 2)
            try Learning(index, at: next + 2).learn([selected.id], at: next + 3)
            #expect(try index.today(at: next + 3).items.map(\.done) == [true])
            #expect(try Learning(index, at: next + 3).selected.isEmpty)
        }
    }

    @Test func nextReadingWaitsForItsSubjectAndSurvivesSkippedDays() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let path = "llm/notes/资料.md"
            var plan = try ReadingPlan(index)
            try plan.readNext(path, at: start)
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".facet/plans").path))
            let next = start + 86400
            let other = try Learning(index, at: next, minutes: 5)
            #expect(!other.candidates.contains { $0.path == path })
            #expect(try index.today(at: next).items.isEmpty)
            let date = start + 6 * 86400
            let preview = try Learning(index, at: date, minutes: 120)
            #expect(preview.candidates.contains { $0.id == model })
            let article = try #require(preview.candidates.first { $0.path == path })
            let later = try Learning(index, at: date + 86400, minutes: 120)
            #expect(later.candidates.map(\.id) == preview.candidates.map(\.id))
            #expect(later.planned == 0 && later.history.isEmpty)
            try later.generate([article.id], at: date + 86400)
            let confirmed = try Learning(index, at: date + 86400)
            #expect(confirmed.selected.isEmpty && confirmed.reading.map(\.path) == [path])
            let missed = try Learning(index, at: date + 2 * 86400)
            #expect(missed.reading.isEmpty && missed.candidates.first?.id == article.id)
        }
    }

    @Test func manualAddUsesFullEstimatesEvenWithNoTimeLeft() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ offset: TimeInterval) throws -> Learning {
                try Learning(index, at: start + offset, minutes: 5, preview: false)
            }
            try study(-86400).learn([model], at: start - 86400)
            let first = try study(0)
            let article = "llm/notes/资料.md"
            try first.offerReading(article, at: start)
            try study(1).addToToday("agent:wiki/工具.md", at: start + 1)
            let full = try study(2)
            #expect(full.remainingMinutes == 0 && full.planned == 8)
            try full.generate([model, StudyTask.readingID(article)], at: start + 2)
            let added = try study(3)
            #expect(added.reviews.first?.minutes == 5 && added.reading.first?.minutes == 8)
            #expect(added.planned == 21 && added.budget == 5 && added.candidates.isEmpty)
        }
    }

    @Test func dueReviewKeepsItsSourceWhenSuggestedOrReturned() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ offset: TimeInterval) throws -> Learning {
                try Learning(index, at: start + offset, preview: false)
            }
            try study(-86400).learn([model], at: start - 86400)
            let due = try study(0)
            let review = try #require(due.candidates.first)
            #expect(review.reason == "复习" && review.suggestion == nil && review.point?.task == nil)
            #expect(review.isLocalCandidate && review.needsGrade)
            let pick = Learning.Pick(path: review.path, reason: "复习", candidateID: model)
            _ = try due.add([pick], day: due.day, wish: nil, at: start + 1)
            let suggested = try study(2)
            #expect(suggested.candidates.first?.suggestion == "复习")
            #expect(suggested.candidates.first?.isLocalCandidate == false)
            try suggested.generate([model], at: start + 2)
            let today = try study(3)
            try today.returnToCandidates(#require(today.today.first), at: start + 3)
            let returned = try #require(study(4).candidates.first)
            #expect(returned.reason == "手动选择" && returned.point?.task?.type == .backlog && !returned.removable)
            #expect(!returned.isLocalCandidate && returned.needsGrade)
        }
    }

    @Test func unfinishedTasksStayListedUntilRemoved() throws {
        try withWorkspace { root, db in
            for name in ["甲", "乙"] {
                try Data("# \(name)\n正文".utf8).write(to: root.appendingPathComponent("llm/wiki/\(name).md"))
            }
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ date: Date) throws -> Learning { try Learning(index, at: date, preview: false) }
            let carried = "llm:wiki/甲.md", suggested = "llm:wiki/乙.md"
            try study(start).addToToday(carried, at: start)
            #expect(throws: FacetError.self) { try study(start + 1).removeCandidate(carried, at: start + 1) }
            let next = start + 86400
            try index.workspace.appendLog([PointEvent(type: .candidate, at: next, id: suggested, minutes: 5, reason: "新推荐")])
            let current = try study(next + 1)
            #expect(current.mainCandidates.map(\.id) == [carried, suggested])
            #expect(current.mainCandidates.first?.unfinished == true)
            try current.removeCandidate(carried, at: next + 2)
            #expect(try study(next + 3).candidates.map(\.id) == [suggested])
            // 其他设备迟到的移出记录不影响当天重新加入的待办。
            try study(next + 4).addToToday(carried, at: next + 4)
            try index.workspace.appendLog([PointEvent(type: .remove, at: next + 5, id: carried)])
            #expect(try study(next + 6).selected.map(\.id) == [carried])
        }
    }

    @Test func unfinishedReviewStaysListedWhenOthersFold() throws {
        try withWorkspace { root, db in
            let names = (1...6).map { "复习\($0)" }
            for name in names {
                try Data("# \(name)\n正文".utf8).write(to: root.appendingPathComponent("llm/wiki/\(name).md"))
            }
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ date: Date) throws -> Learning { try Learning(index, at: date, preview: false) }
            let ids = names.map { "llm:wiki/\($0).md" }
            try study(start).learn(Set(ids), at: start)
            let next = start + 86400
            try study(next).generate([ids[0]], at: next)
            let current = try study(next + 86400)
            #expect(current.candidates.count(where: \.needsGrade) == 6)
            #expect(current.mainCandidates.map(\.id) == [ids[0]])
        }
    }

    @Test func budgetAndCarry() throws {
        try withWorkspace { root, db in
            for i in 0..<8 {
                try String(repeating: "大", count: 4100).write(to: root.appendingPathComponent("llm/wiki/长文\(i).md"), atomically: true, encoding: .utf8)
            }
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ date: Date, _ minutes: Int) throws -> Learning { try Learning(index, at: date, minutes: minutes) }
            let first = try study(start, 200)
            let long = Set(first.points.keys.filter { $0.contains("长文") })
            #expect(first.candidates.filter { $0.recommended && long.contains($0.id) }.count == 5)
            try first.learn(long, at: start)
            let next = start + 86400
            let preview = try study(next, 6)
            let recommended = preview.candidates.filter(\.recommended)
            #expect(preview.limit(for: preview.candidates) != nil)
            #expect(preview.limit(for: recommended) == nil)
            #expect(preview.limit(for: Array(preview.candidates.prefix(4))) == nil)
            #expect(preview.mainCandidates.isEmpty && preview.recommendedReviews.count == 3)
            try preview.addRecommendedReviews(at: next)
            let small = try study(next, 6)
            #expect(small.planned == 6)
            #expect(small.deferred == 5)
            #expect(small.selected.allSatisfy { $0.due != nil })
            for point in small.selected { try small.rate(point.id, grade: .easy, at: next) }
            #expect(try study(next, 6).selected.isEmpty)
            let pending = try study(next + 86400, 45)
            #expect(pending.candidates.count == 5)
            try pending.generate(Set(pending.candidates.map(\.id)), at: next + 86400)
            let later = try study(next + 86400, 45)
            #expect(later.selected.count == 5)
            #expect(later.deferred == 0)
            #expect(later.selected.allSatisfy { $0.due == small.day })
            #expect(later.topics["llm"] == 11)
            #expect(try study(next, 120).candidates.compactMap(\.point).allSatisfy { $0.due != nil })
            let fresh = try #require(study(start, 120).candidates.compactMap(\.point).first { $0.due == nil })
            #expect(fresh.library != "llm")
        }
    }

    @Test func readingAndReviewShareOneSlot() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            try Learning(index, at: start).learn([model], at: start)
            let date = start + 86400
            let preview = try Learning.recommendationPreview(index, at: date, minutes: 45)
            _ = try preview.add([.init(path: "llm/wiki/模型 A.md", reason: "重读")], day: preview.day, wish: nil, at: date)
            try Learning(index, at: date, minutes: 8).generate([model], at: date)
            let study = try Learning(index, at: date, minutes: 8)
            #expect(study.reading.isEmpty)
            #expect(study.selected.map(\.id) == [model])
            #expect(study.selected.first?.assignment?.reason == "重读")
            try study.rate(model, grade: .good, at: date)
            let updated = try ReadingPlan(index)
            #expect(updated.items.isEmpty)
            let after = try Learning(index, at: date, minutes: 8)
            #expect(after.spent == 8)
            #expect(after.history[after.day] == [model] && after.readingHistory.isEmpty)
            #expect(after.selected.isEmpty)
        }
    }

    @Test func paperQuestionsKeepTheirOwnPathsAndProgress() throws {
        try withWorkspace { root, db in
            let main = "llm/notes/thin/note.md"
            let companion = "llm/notes/thin/understanding.md"
            try FileManager.default.createDirectory(at: root.appendingPathComponent("llm/notes/thin"), withIntermediateDirectories: true)
            try Data("主笔记的问题 ^q-main\n".utf8).write(to: root.appendingPathComponent(main))
            try Data("附页的问题 ^q-extra\n".utf8).write(to: root.appendingPathComponent(companion))
            let index = try Index(workspace: root, scope: "llm", databaseURL: db)
            let preview = try Learning(index, at: start, minutes: 120)
            let question = try #require(preview.candidates.first { $0.path == main })
            let extra = try #require(preview.candidates.first { $0.path == companion })
            let picks = [Learning.Pick(path: companion, reason: "附页自测", candidateID: extra.id)]
            let accepted = preview.selection(picks, day: preview.day).accepted
            #expect(accepted.map(\.path) == [companion])
            #expect(try preview.add(accepted, day: preview.day, wish: nil, at: start).count == 1)
            try Learning(index, at: start + 1, minutes: 120).generate([question.id], at: start + 1)
            let pending = try Learning(index, at: start + 2)
            let paper = [Learning.Pick(path: main, reason: "阅读全文")]
            #expect(try pending.add(paper, day: pending.day, wish: "精读", at: start + 2).count == 1)
            let box = try Learning(index, at: start + 3)
            let article = try #require(box.candidates.first { $0.article?.path == main })
            try box.generate([article.id], at: start + 3)
            let study = try Learning(index, at: start + 4)
            try study.confirm(study.material(main, finish: false), chosen: [question.id], at: start + 4)
            let pinned = try Learning(index, at: start + 4)
            let whole = try pinned.material(main, finish: true)
            #expect(whole.separate.contains(question.id) && whole.preselected.isEmpty)
            let request = try study.material(main, finish: true, pointID: question.id)
            try study.confirm(request, chosen: [question.id], at: start + 4)
            let result = try Learning(index, at: start + 5)
            #expect(result.reading.map(\.path) == [main])
            #expect(result.spent == question.minutes && result.planned == article.minutes)
            let items = try index.today(at: start + 5).items
            #expect(items.map(\.text) == ["[[\(main)]]", "[[\(main)#^q-main]]"])
            #expect(items.map(\.done) == [false, true])
        }
    }

    @Test func researchPaperQuestionDoesNotReserveTheWholePaper() throws {
        try withWorkspace { root, db in
            try Data("facet: 1\nid: cv-crack\nstudy_area: research\n".utf8).write(to: root.appendingPathComponent("computer-vision/facet.yaml"))
            let file = root.appendingPathComponent("computer-vision/notes/another/note.md")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("问题 ^q-other\n".utf8).write(to: file)
            let index = try Index(workspace: root, databaseURL: db)
            let first = "cv-crack/notes/thin/note.md", second = "cv-crack/notes/another/note.md"
            var plan = try ReadingPlan(index)
            try plan.offer(first, at: start)
            try plan.offer(second, at: start + 1)
            let question = "cv-crack:notes/another/note.md#^q-other"
            try index.workspace.appendLog([PointEvent(type: .backlog, at: start + 2, id: question)])
            let box = try Learning(index, at: start + 3, minutes: 60, preview: false)
            let chosen: Set = [StudyTask.readingID(first), question]
            #expect(Set(box.candidates.filter(\.recommended).map(\.id)) == chosen)
            try box.generate(chosen, at: start + 3)
            let today = try Learning(index, at: start + 4, preview: false)
            #expect(today.planned == 30 && today.limit(for: today.candidates) == ReadingPlan.paperLimit)
        }
    }

    @Test func questionsShareTheirLargeDocumentSlot() throws {
        try withWorkspace { root, db in
            let article = String(repeating: "题", count: 4000) + "\n\n第一问 ^q-one\n\n第二问 ^q-two\n"
            for i in 1...6 {
                try article.write(to: root.appendingPathComponent("llm/notes/\(i).md"), atomically: true, encoding: .utf8)
            }
            let index = try Index(workspace: root, scope: "llm", databaseURL: db)
            let first = try Learning(index, at: start)
            let questions = Set(first.points.keys.filter { $0.contains("#^q-") })
            try #require(questions.count == 12)
            try first.learn(questions, at: start)
            let preview = try Learning(index, at: start + 86400, minutes: 120)
            #expect(throws: FacetError.self) { try preview.generate(questions, at: start + 86400) }
            #expect(try index.today(at: start + 86400).items.isEmpty)
            try preview.generate(Set(preview.candidates.filter(\.recommended).map(\.id)), at: start + 86400)
            let next = try Learning(index, at: start + 86400, minutes: 120)
            #expect(next.selected.count == 10)
            #expect(Set(next.selected.map(\.path)).count == 5)
            #expect(next.deferred == 2 && next.planned == 50)
            let sixth = try #require(next.candidates.first { questions.contains($0.id) })
            try next.offerReading(sixth.path, at: start + 86401)
            let full = try Learning(index, at: start + 86402)
            let extra = try #require(full.plan.items.first { full.plan.targets[$0.path] == sixth.path })
            #expect(throws: FacetError.self) { try full.changeReading(extra, to: .today, at: start + 86402) }
            #expect(full.plan.lastWrite == nil)
        }
    }
}
